import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/app.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/screens/bookshelf_screen.dart';
import 'package:read_pilot/ui/screens/discover_screen.dart';
import 'package:read_pilot/ui/screens/profile_screen.dart';
import 'package:sembast/sembast_memory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database database;
  late AppController controller;

  setUp(() async {
    database = await databaseFactoryMemory.openDatabase(
      'shelf-tabs-${DateTime.now().microsecondsSinceEpoch}',
    );
    controller = AppController(AppRepository(database), SourceEngine());
    await controller.initialize();
  });
  tearDown(() async {
    controller.dispose();
    await database.close();
  });

  Future<void> openShelf(WidgetTester tester, Size size) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(ReadPilotApp(controller: controller));
    await tester.pumpAndSettle();
  }

  // Hidden tabs still count: checking only visible widgets would miss eager builds.
  void expectMountedTabs(List<Type> expected) {
    final mounted = find.byWidgetPredicate(
      (widget) =>
          widget is BookshelfScreen ||
          widget is DiscoverScreen ||
          widget is ProfileScreen,
      skipOffstage: false,
    );
    expect(
      mounted.evaluate().map((element) => element.widget.runtimeType),
      unorderedEquals(expected),
    );
  }

  Future<void> select(WidgetTester tester, int index) async {
    await tester.tap(find.byKey(Key('nav-$index')));
    await tester.pumpAndSettle();
  }

  testWidgets('phone opens tabs on demand and preserves the discovery draft', (
    tester,
  ) async {
    await openShelf(tester, const Size(390, 844));
    expectMountedTabs([BookshelfScreen]);

    await tester.runAsync(() => controller.createShelfGroup('待读'));
    await tester.pumpAndSettle();
    expect(find.text('待读'), findsOneWidget);
    expectMountedTabs([BookshelfScreen]);

    await select(tester, 1);
    expectMountedTabs([BookshelfScreen, DiscoverScreen]);
    final input = find.byKey(const Key('discover-search-field'));
    await tester.enterText(input, '未提交的书名');

    await select(tester, 2);
    expect(find.byType(ProfileScreen), findsOneWidget);
    final profile = tester.element(find.byType(ProfileScreen));
    expectMountedTabs([BookshelfScreen, DiscoverScreen, ProfileScreen]);

    await select(tester, 0);
    expect(find.text('待读'), findsOneWidget);
    await select(tester, 1);
    expect(find.text('未提交的书名'), findsOneWidget);
    await select(tester, 2);
    expect(tester.element(find.byType(ProfileScreen)), same(profile));
  });

  testWidgets('desktop sidebar opens profile without preloading discovery', (
    tester,
  ) async {
    await openShelf(tester, const Size(1280, 900));
    expect(find.byKey(const Key('nav-sources')), findsOneWidget);
    expectMountedTabs([BookshelfScreen]);

    await select(tester, 2);
    expect(find.byType(ProfileScreen), findsOneWidget);
    expectMountedTabs([BookshelfScreen, ProfileScreen]);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.byType(ProfileScreen))).brightness,
      Brightness.dark,
    );
    expectMountedTabs([BookshelfScreen, ProfileScreen]);

    await select(tester, 1);
    expect(find.byKey(const Key('discover-search-field')), findsOneWidget);
    expectMountedTabs([BookshelfScreen, DiscoverScreen, ProfileScreen]);
  });
}

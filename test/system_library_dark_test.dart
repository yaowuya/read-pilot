import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/app_shell.dart';
import 'package:read_pilot/ui/components/book_details.dart';
import 'package:read_pilot/ui/design_icons.dart';
import 'package:read_pilot/ui/theme.dart';
import 'package:sembast/sembast_memory.dart' hide Finder;

void main() {
  late AppController app;
  late Database database;
  setUp(() async {
    database = await databaseFactoryMemory.openDatabase(
      'system-library-${DateTime.now().microsecondsSinceEpoch}',
    );
    app = AppController(AppRepository(database), SourceEngine());
    await app.initialize();
  });
  tearDown(() async {
    app.dispose();
    await database.close();
  });

  Finder key(String value) => find.byKey(Key(value));
  Future<void> switchSystem(WidgetTester tester, Brightness value) async {
    tester.binding.platformDispatcher.platformBrightnessTestValue = value;
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(
      tester.binding.platformDispatcher.clearPlatformBrightnessTestValue,
    );
    tester.binding.platformDispatcher.platformBrightnessTestValue =
        Brightness.light;
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme(),
        darkTheme: appTheme(Brightness.dark),
        themeMode: ThemeMode.system,
        home: home,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('已展开的书架筛选面板与底部导航随系统切换，保留筛选操作', (tester) async {
    await open(tester, AppShell(controller: app));
    final nav = find.descendant(of: key('nav-0'), matching: find.byType(Text));
    expect(tester.widget<Text>(nav).style!.color, const Color(0xFF202833));
    await tester.tap(key('shelf-status-filter'));
    await tester.pumpAndSettle();
    final check = find.descendant(
      of: key('shelf-status-all'),
      matching: find.byIcon(DesignIcons.check),
    );
    final sheetSurface = find
        .descendant(
          of: find.byType(BottomSheet),
          matching: find.byType(Material),
        )
        .first;
    expect(
      tester.widget<Material>(sheetSurface).color,
      AppPalette.light.surface,
    );
    expect(tester.widget<Icon>(check).color, AppPalette.light.blue);
    await switchSystem(tester, Brightness.dark);
    expect(
      tester.widget<Material>(sheetSurface).color,
      AppPalette.dark.surface,
    );
    expect(tester.widget<Icon>(check).color, AppPalette.dark.blue);
    await tester.tap(key('shelf-status-all'));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(nav).style!.color, AppPalette.dark.ink);
    expect(
      tester.widget<Text>(key('shelf-count')).style!.color,
      AppPalette.dark.muted,
    );
  });

  testWidgets('笔记二级路由切回日间后保留搜索词与原有颜色', (tester) async {
    await open(tester, AppShell(controller: app));
    await tester.tap(key('nav-2'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(DesignIcons.notebookPen));
    await tester.pumpAndSettle();
    final input = key('notes-search-field');
    await tester.enterText(input, '浮生');
    await switchSystem(tester, Brightness.dark);
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      AppPalette.dark.surface,
    );
    expect(
      tester.widget<Text>(key('notes-count')).style!.color,
      AppPalette.dark.muted,
    );
    expect(tester.widget<TextField>(input).controller!.text, '浮生');
    await switchSystem(tester, Brightness.light);
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      AppPalette.light.surface,
    );
    expect(
      tester.widget<Text>(key('notes-count')).style!.color,
      const Color(0xFFA6AEB9),
    );
    expect(tester.widget<TextField>(input).controller!.text, '浮生');
  });

  testWidgets('已打开的图书详情菜单跟随系统，而不会锁定打开时的主题', (tester) async {
    await open(
      tester,
      BookDetails(book: app.books.first, controller: app, onRead: (_) {}),
    );
    await tester.tap(key('book-more'));
    await tester.pumpAndSettle();
    final action = find.descendant(
      of: key('book-text-rules'),
      matching: find.byIcon(DesignIcons.eraser),
    );
    expect(tester.widget<Icon>(action).color, AppPalette.light.muted);
    await switchSystem(tester, Brightness.dark);
    expect(tester.widget<Icon>(action).color, AppPalette.dark.muted);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      tester.widget<Scaffold>(key('book-details-page')).backgroundColor,
      AppPalette.dark.surface,
    );
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/app.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/reader_settings.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/components/brand_mark.dart';
import 'package:sembast/sembast_memory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database database;
  late AppController controller;

  setUp(() async {
    database = await databaseFactoryMemory.openDatabase(
      'widgets-${DateTime.now().microsecondsSinceEpoch}',
    );
    controller = AppController(AppRepository(database), SourceEngine());
    await controller.initialize();
  });
  tearDown(() async {
    controller.dispose();
    await database.close();
  });

  blueNavDot() => find.descendant(
    of: find.byKey(const Key('nav-0')),
    matching: find.byWidgetPredicate((widget) {
      final decoration = widget is Container ? widget.decoration : null;
      return decoration is BoxDecoration && decoration.shape == BoxShape.circle;
    }),
  );

  // 阅读页默认沉浸式，操作顶栏/底栏前需先点正文中部唤出工具栏。
  Future<void> showChrome(WidgetTester tester) async {
    if (find.byKey(const Key('reader-settings')).evaluate().isNotEmpty) return;
    final paged = find.byKey(const Key('reader-paged-view'));
    final body = paged.evaluate().isNotEmpty
        ? paged
        : find.byKey(const Key('reader-scrolling-view'));
    await tester.tapAt(tester.getRect(body).center);
    await tester.pumpAndSettle();
  }

  testWidgets('bookshelf is usable on a narrow phone', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ReadPilotApp(controller: controller));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('shelf-title')), findsOneWidget);
    expect(find.text('阅航'), findsNothing);
    // The phone layout has no global brand bar: each screen owns its header.
    expect(find.bySemanticsLabel('阅读标志'), findsNothing);
    expect(find.byKey(const Key('book-public-fusheng')), findsOneWidget);
    // The draft's shelf header carries a circular 添加 button; import, search
    // and group management all live behind it.
    expect(find.byKey(const Key('shelf-add')), findsOneWidget);
    expect(find.byKey(const Key('shelf-search-action')), findsOneWidget);
    // The draft's tab bar is hand drawn: three tabs, no Material NavigationBar.
    expect(find.byKey(const Key('nav-0')), findsOneWidget);
    expect(find.byKey(const Key('nav-2')), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(blueNavDot(), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('opens a book and persists chapter navigation', (tester) async {
    await tester.pumpWidget(ReadPilotApp(controller: controller));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('book-public-fusheng')),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('book-public-fusheng')));
    await tester.pumpAndSettle();
    await showChrome(tester);
    expect(find.byKey(const Key('reader-settings')), findsOneWidget);
    await tester.tap(find.byKey(const Key('reader-next')));
    await tester.pumpAndSettle();
    expect(controller.book('public-fusheng')!.position.chapterIndex, 1);
    await tester.tap(find.byKey(const Key('reader-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('book-public-fusheng')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('can create a reading note from the reader', (tester) async {
    await tester.pumpWidget(ReadPilotApp(controller: controller));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('book-public-fusheng')),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('book-public-fusheng')));
    await tester.pumpAndSettle();
    await showChrome(tester);
    await tester.tap(find.byKey(const Key('reader-bookmark')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('note-input')), '这一段值得再读。');
    await tester.tap(find.text('保存书签'));
    await tester.pumpAndSettle();
    expect(controller.bookmarks.single.note, '这一段值得再读。');
    expect(tester.takeException(), isNull);
  });

  testWidgets('new chapter keeps its heading visible', (tester) async {
    await tester.pumpWidget(ReadPilotApp(controller: controller));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('book-public-fusheng')));
    await tester.tap(find.byKey(const Key('book-public-fusheng')));
    await tester.pumpAndSettle();
    // 沉浸态的紧凑页头高 36，正文标题从它下面开始，不能被挡住。
    final body =
        find.byKey(const Key('reader-paged-view')).evaluate().isNotEmpty
        ? find.byKey(const Key('reader-paged-view'))
        : find.byKey(const Key('reader-scrolling-view'));
    final bodyHeading = find.descendant(
      of: body,
      matching: find.text('卷一 · 闺房记乐'),
    );
    expect(bodyHeading, findsOneWidget);
    expect(tester.getTopLeft(bodyHeading).dy, greaterThanOrEqualTo(36));
    expect(controller.book('public-fusheng')!.position.paragraphIndex, 0);
  });

  testWidgets('night theme is applied and persisted from the reader', (
    tester,
  ) async {
    await tester.pumpWidget(ReadPilotApp(controller: controller));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('book-public-fusheng')));
    await tester.tap(find.byKey(const Key('book-public-fusheng')));
    await tester.pumpAndSettle();
    await showChrome(tester);
    await tester.tap(find.byKey(const Key('reader-settings')));
    await tester.pumpAndSettle();
    final night = find.bySemanticsLabel('阅读背景 夜间');
    await tester.ensureVisible(night);
    await tester.tap(night);
    await tester.pumpAndSettle();
    expect(controller.settings.theme, ReaderTheme.dark);
    final saved = await tester.runAsync(controller.repository.settings);
    expect(saved!.theme, ReaderTheme.dark);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cold start restores a valid reader URL', (tester) async {
    tester.binding.platformDispatcher.defaultRouteNameTestValue =
        '/read/public-fusheng';
    addTearDown(
      tester.binding.platformDispatcher.clearDefaultRouteNameTestValue,
    );
    await tester.pumpWidget(ReadPilotApp(controller: controller));
    await tester.pumpAndSettle();
    // 阅读页默认沉浸式：冷启动直接进正文，不显示顶栏。
    expect(find.byKey(const Key('reader-compact-heading')), findsOneWidget);
    expect(find.byKey(const Key('reader-back')), findsNothing);
    await showChrome(tester);
    expect(find.byKey(const Key('reader-back')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('unknown reader URL safely opens the shelf', (tester) async {
    tester.binding.platformDispatcher.defaultRouteNameTestValue =
        '/read/missing-book';
    addTearDown(
      tester.binding.platformDispatcher.clearDefaultRouteNameTestValue,
    );
    await tester.pumpWidget(ReadPilotApp(controller: controller));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('shelf-title')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('profile opens bounded local reading history', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ReadPilotApp(controller: controller));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    final logo = find.byType(BrandMark);
    expect(logo, findsOneWidget);
    expect(
      tester.getRect(logo).right,
      lessThan(tester.getRect(find.text('阅读者')).left),
    );
    expect(
      tester.getRect(logo).bottom,
      greaterThan(tester.getRect(find.text('阅读者')).top),
    );
    expect(find.text('阅读记录'), findsOneWidget);
    await tester.tap(find.text('阅读记录'));
    await tester.pumpAndSettle();
    expect(find.text('本周阅读时长'), findsOneWidget);
    expect(find.byKey(const Key('history-stat-duration')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('library search opens the search screen from the shelf', (
    tester,
  ) async {
    await tester.pumpWidget(ReadPilotApp(controller: controller));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('shelf-search-action')));
    await tester.pumpAndSettle();
    expect(find.text('搜索'), findsWidgets);
    // Search screen owns filtering; the shelf itself no longer has an inline pill.
    expect(find.byKey(const Key('shelf-search')), findsNothing);
  });
}

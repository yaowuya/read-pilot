import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/ui/screens/bookshelf_screen.dart';
import 'package:read_pilot/ui/theme.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/components/shelf_cover.dart';
import 'package:sembast/sembast_memory.dart' hide Finder;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database db;
  late AppController app;
  const one = 'public-fusheng', two = 'public-zhaohua';
  Finder key(String id) => find.byKey(Key(id));
  setUp(() async {
    db = await databaseFactoryMemory.openDatabase(
      'design-${DateTime.now().microsecondsSinceEpoch}',
    );
    app = AppController(AppRepository(db), SourceEngine());
    await app.initialize();
  });
  tearDown(() async {
    app.dispose();
    await db.close();
  });
  Future<void> pump(
    WidgetTester t, {
    double width = 390,
    double textScale = 1,
    GlobalKey<NavigatorState>? navigatorKey,
    VoidCallback? onImport,
    VoidCallback? onSources,
    ValueChanged<Book>? onDetails,
  }) async {
    t.view.physicalSize = Size(width, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      MaterialApp(
        theme: appTheme(),
        navigatorKey: navigatorKey,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: app,
            builder: (_, _) => BookshelfScreen(
              controller: app,
              onOpen: (_) {},
              onDetails: onDetails ?? (_) {},
              onDiscover: () {},
              onImport: onImport ?? () {},
              onSources: onSources,
              onSearch: () {},
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, String id) async {
    await t.ensureVisible(key(id));
    await t.tap(key(id));
    await t.pumpAndSettle();
  }

  testWidgets('取消移动不改变历史多归属；确认后只变所选书，可移回根', (t) async {
    final ids = (await t.runAsync(() async {
      final a = await app.createShelfGroup('文集');
      final b = await app.createShelfGroup('重读');
      for (final group in [a, b]) {
        for (final id in [one, two]) {
          await app.setShelfGroupMembership(group.id, id, true);
        }
      }
      return [a.id, b.id];
    }))!;
    await pump(t);
    await tap(t, 'shelf-select');
    expect(find.textContaining('包含分组内书籍'), findsOneWidget);
    await tap(t, 'book-$one');
    await tap(t, 'shelf-batch-group');
    await tap(t, 'shelf-group-target-${ids.last}');
    await tap(t, 'shelf-move-cancel');
    expect(app.shelfGroups.where((g) => g.containsBook(one)), hasLength(2));
    await tap(t, 'shelf-batch-group');
    await tap(t, 'shelf-group-target-${ids.last}');
    await tap(t, 'shelf-move-confirm');
    expect(
      app.shelfGroups.where((g) => g.containsBook(one)).single.id,
      ids.last,
    );
    expect(app.shelfGroups.where((g) => g.containsBook(two)), hasLength(2));
    expect(key('shelf-group-row'), findsOneWidget);
    await t.longPress(key('book-$one'));
    await t.pumpAndSettle();
    await tap(t, 'shelf-batch-group');
    await tap(t, 'shelf-group-target-root');
    await tap(t, 'shelf-move-confirm');
    expect(key('shelf-title'), findsOneWidget);
    expect(key('book-$one'), findsOneWidget);
    expect(
      (await t.runAsync(
        app.repository.shelfGroups,
      ))!.where((g) => g.containsBook(one)),
      isEmpty,
    );
    expect(app.shelfGroups.where((g) => g.containsBook(two)), hasLength(2));
  });

  testWidgets('零分组也可创建并移入；更多中可按作者多选、调整顺序', (t) async {
    await pump(t);
    await t.longPress(key('book-$one'));
    await t.pumpAndSettle();
    await tap(t, 'shelf-batch-group');
    await tap(t, 'shelf-move-new');
    await t.enterText(key('shelf-group-name'), '睡前读');
    await tap(t, 'shelf-group-save');
    expect(app.shelfGroups.single.bookIds, {one});
    expect(key('shelf-group-row'), findsOneWidget);
    final second = (await t.runAsync(() => app.createShelfGroup('随笔')))!.id;
    await t.runAsync(() => app.setShelfGroupMembership(second, two, true));
    await tap(t, 'shelf-group-manage');
    await tap(t, 'shelf-group-menu-add');
    await t.enterText(key('shelf-picker-search'), app.book(two)!.author);
    await t.pumpAndSettle();
    await tap(t, 'shelf-group-pick-$two');
    await t.enterText(key('shelf-picker-search'), '');
    await t.pumpAndSettle();
    await tap(t, 'shelf-group-pick-public-renjian');
    expect(app.shelfGroups.last.bookIds, {two});
    await tap(t, 'shelf-picker-confirm');
    expect(app.shelfGroups.first.bookIds, hasLength(3));
    expect(app.shelfGroups.last.bookIds, isEmpty);
    await tap(t, 'shelf-group-manage');
    await tap(t, 'shelf-group-down');
    expect((await t.runAsync(app.repository.shelfGroups))!.first.id, second);
    await t.longPress(key('book-$one'));
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(key('shelf-group-row'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(key('shelf-title'), findsOneWidget);
  });

  testWidgets('空书架只展示入门操作；直接添加书源或新建分组', (t) async {
    await t.runAsync(() async {
      for (final b in [...app.books]) {
        await app.removeBook(b.id);
      }
    });
    var imports = 0, sources = 0;
    await pump(t, onImport: () => imports++, onSources: () => sources++);
    expect(key('shelf-status-filter'), findsNothing);
    expect(key('shelf-foot'), findsNothing);
    expect(t.getSize(key('shelf-empty-symbol')), const Size.square(92));
    expect(t.getSize(key('shelf-empty-import')), const Size(205, 48));
    expect(find.text('添加书源'), findsWidgets);
    await tap(t, 'shelf-empty-new');
    expect(key('shelf-group-name'), findsOneWidget);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    await tap(t, 'shelf-empty-sources');
    await tap(t, 'shelf-empty-import');
    expect(sources, 1);
    expect(imports, 1);
    expect(app.books, isEmpty);
  });

  testWidgets('根书架按实际阅读时间混排，组取最新成员，平局保留原顺序', (t) async {
    const single = 'public-renjian';
    final tiles = (await t.runAsync(() async {
      final empty = await app.createShelfGroup('空组');
      final mixed = await app.createShelfGroup('重读', moveBooks: {one, two});
      final shared = await app.createShelfGroup('另一个书单');
      await app.setShelfGroupMembership(shared.id, two, true);
      final fresh = await app.importText(Uint8List.fromList([65]), '新书.txt');
      final unread = await app.importText(Uint8List.fromList([66]), '未读.txt');
      final unreadGroup = await app.createShelfGroup(
        '未读组',
        moveBooks: {unread.id},
      );
      // 即使历史阅读早于 Unix 纪元，也比「从未阅读」靠前。
      final time = DateTime.utc(1965);
      for (final (id, opened) in [
        (one, DateTime.utc(1960)),
        (two, time),
        (single, time.add(const Duration(milliseconds: 1))),
      ]) {
        await app.repository.saveBook(
          app.book(id)!.copyWith(lastOpenedAt: opened),
        );
      }
      await app.initialize();
      return (
        empty: 'shelf-group-${empty.id}',
        mixed: 'shelf-group-${mixed.id}',
        shared: 'shelf-group-${shared.id}',
        unreadGroup: 'shelf-group-${unreadGroup.id}',
        fresh: 'book-${fresh.id}',
      );
    }))!;
    await pump(t);
    void expectOrder(List<String> expected) {
      final actual = [...expected]
        ..sort((a, b) {
          final p = t.getTopLeft(key(a)), q = t.getTopLeft(key(b));
          final row = p.dy.compareTo(q.dy);
          return row == 0 ? p.dx.compareTo(q.dx) : row;
        });
      expect(actual, expected);
    }

    expectOrder([
      'book-$single',
      tiles.mixed,
      tiles.shared,
      tiles.empty,
      tiles.unreadGroup,
      tiles.fresh,
    ]);
    expect(key('book-$two'), findsNothing);
    await t.runAsync(() => app.savePosition(one, const ReadingPosition()));
    await t.pumpAndSettle();
    expectOrder([tiles.mixed, 'book-$single', tiles.shared]);
    expect(find.byTooltip('继续阅读浮生六记'), findsOneWidget);
  });

  testWidgets('390px 网格使用 2:2.9 书封和四格文件夹；状态筛选隐藏空匹配', (t) async {
    final ids = (await t.runAsync(() async {
      final a = await app.createShelfGroup('在读分组');
      final b = await app.createShelfGroup('空组');
      await app.setShelfGroupMembership(a.id, one, true);
      await app.savePosition(one, const ReadingPosition(chapterIndex: 1));
      await app.savePosition(
        two,
        const ReadingPosition(chapterIndex: 1),
        finished: true,
      );
      return [a.id, b.id];
    }))!;
    await pump(t);
    final cover = t.getRect(key('book-$two'));
    expect(cover.width, closeTo((390 - 25 * 2 - 22 * 2) / 3, .01));
    expect(cover.height / cover.width, closeTo(1.45, .01));
    final row = [cover, for (final id in ids) t.getRect(key('shelf-group-$id'))]
      ..sort((a, b) => a.left.compareTo(b.left));
    expect(row.first.left, 25);
    for (var i = 1; i < row.length; i++) {
      expect(row[i].left - row[i - 1].right, closeTo(22, .01));
    }
    final mini = t.getSize(
      find.descendant(
        of: key('shelf-group-${ids.first}'),
        matching: find.byType(ShelfCover),
      ),
    );
    expect(mini.width, closeTo((cover.width - 2 * (7 + 1) - 7) / 2, .01));
    expect(mini.height, closeTo((cover.height - 2 * (9 + 1) - 7) / 2, .01));
    expect(find.byTooltip('继续阅读浮生六记'), findsOneWidget);
    await tap(t, 'shelf-status-filter');
    await tap(t, 'shelf-status-reading');
    expect(key('shelf-group-${ids.first}'), findsOneWidget);
    expect(key('shelf-group-${ids.last}'), findsNothing);
    expect(key('book-$one'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('390px 首屏：真实字体下续读卡、两排标签按内容布局，不累积行距误差', (t) async {
    await (FontLoader(
      'NotoSansSC',
    )..addFont(rootBundle.load('assets/fonts/NotoSansSC.ttf'))).load();
    await t.runAsync(() async {
      final books = app.books;
      await app.createShelfGroup('文学', moveBooks: {books.first.id});
      await app.createShelfGroup('小说', moveBooks: {books[1].id});
      await app.createShelfGroup(
        '散文',
        moveBooks: {for (final b in books.skip(2).take(books.length - 3)) b.id},
      );
      await app.savePosition(
        books.first.id,
        const ReadingPosition(chapterIndex: 1),
      );
    });
    await pump(t);
    final row1 = t.getCenter(find.text('文学')).dy;
    final row2 = t.getCenter(find.text('添加书籍')).dy;
    // Snapshot frames include a 48px system inset. The HTML also has a 1px
    // device border; unlike app content it narrows each cover by 2/3px.
    for (final group in ['文学', '小说', '散文']) {
      expect(t.getCenter(find.text(group)).dy + 48, closeTo(453.09, 1.1));
    }
    expect(row2 + 48, closeTo(666.19, 1.1));
    debugPrint(
      '390px shelf caption centers: ${row1 + 48}, ${row2 + 48}; pitch: ${row2 - row1}',
    );
    expect(row2 - row1, closeTo(213.09, 1.1));
    expect(t.getSize(key('shelf-continue-card')).height, 100);
    expect(t.getSize(key('shelf-title-row')).height, 48);
    expect(t.getSize(find.text('文学')).height, 16);
    expect(t.takeException(), isNull);
  });

  testWidgets('360px 大字号：组内打开详情后返回同一组，整理仅列组内书', (t) async {
    final group = (await t.runAsync(
      () => app.createShelfGroup('读过再读', moveBooks: {one}),
    ))!;
    final navigator = GlobalKey<NavigatorState>();
    await pump(
      t,
      width: 360,
      textScale: 1.6,
      navigatorKey: navigator,
      onDetails: (b) => navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(appBar: AppBar(title: Text(b.title))),
        ),
      ),
    );
    expect(t.getTopLeft(key('shelf-group-${group.id}')).dx, 20);
    await tap(t, 'shelf-group-${group.id}');
    expect(t.getSize(key('shelf-group-row')).height, 55);
    await t.tap(find.byTooltip('浮生六记的更多操作'));
    await t.pumpAndSettle();
    await t.tap(find.text('书籍信息'));
    await t.pumpAndSettle();
    expect(key('shelf-group-row'), findsNothing);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(key('shelf-group-row'), findsOneWidget);
    await tap(t, 'shelf-select');
    await tap(t, 'shelf-select-all');
    final check = t.getRect(key('shelf-select-$one'));
    final cover = t.getRect(key('book-$one'));
    expect(check.size, const Size.square(24));
    expect(check.top - cover.top, closeTo(-7, .01));
    expect(check.right - cover.right, closeTo(7, .01));
    expect(t.getSize(key('shelf-batch-bar')).height, greaterThanOrEqualTo(76));
    for (final (id, caption, size) in [
      ('shelf-batch-remove', '移出书架', 11.0),
      ('shelf-batch-group', '分组到 · 1', 12.0),
    ]) {
      final label = find.descendant(of: key(id), matching: find.text(caption));
      final rendered = DefaultTextStyle.of(t.element(label)).style;
      expect(rendered.fontFamily, 'NotoSansSC', reason: caption);
      expect(rendered.fontSize, size);
      expect(t.getSize(key(id)).height, greaterThanOrEqualTo(44));
    }
    expect(find.text('已选 1 本'), findsOneWidget);
    expect(key('book-$two'), findsNothing);
    await tap(t, 'shelf-batch-group');
    expect(t.widget<FilledButton>(key('shelf-move-confirm')).onPressed, isNull);
    expect(app.shelfGroups.single.bookIds, {one});
    expect(t.takeException(), isNull);
  });

  testWidgets('分组很多时目标列表可滚动，确认操作仍保持可见', (t) async {
    await t.runAsync(() async {
      for (var i = 0; i < 14; i++) {
        await app.createShelfGroup('分组 $i');
      }
    });
    await pump(t);
    await tap(t, 'shelf-select');
    await tap(t, 'book-$one');
    await tap(t, 'shelf-batch-group');
    final confirm = key('shelf-move-confirm');
    expect(confirm.hitTestable(), findsOneWidget);
    final footer = t.getRect(confirm);
    await tap(t, 'shelf-group-target-root');
    expect(t.getRect(confirm), footer);
    expect(find.text('移回书架'), findsOneWidget);
    await tap(t, 'shelf-move-cancel');
    expect(find.text('已选 1 本'), findsOneWidget);
  });

  test('移动失败回滚全批及新建；调用方修改选择集不会改写待保存的归属', () async {
    final a = await app.createShelfGroup('A', moveBooks: {one, two});
    final b = await app.createShelfGroup('B');
    await expectLater(
      app.moveShelfBooks({one, 'missing'}, target: b.id),
      throwsStateError,
    );
    await expectLater(
      app.moveShelfBooks({one}, target: 'missing'),
      throwsStateError,
    );
    await expectLater(
      app.createShelfGroup('C', moveBooks: {one, 'missing'}),
      throwsStateError,
    );
    final readBack = await app.repository.shelfGroups();
    expect(readBack.map((g) => g.id), [a.id, b.id]);
    expect(readBack.first.bookIds, {one, two});
    expect(readBack.last.bookIds, isEmpty);
    final ids = {one};
    final pending = app.moveShelfBooks(ids, target: b.id);
    ids
      ..clear()
      ..add(two);
    await pending;
    expect(app.shelfGroups.first.bookIds, {two});
    expect(app.shelfGroups.last.bookIds, {one});
  });
}

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book_source.dart';
import 'package:read_pilot/domain/explore_kind.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/app_shell.dart';
import 'package:read_pilot/ui/components/book_details.dart';
import 'package:read_pilot/ui/components/discovery_edge_back.dart';
import 'package:read_pilot/ui/screens/reader_screen.dart';
import 'package:read_pilot/ui/screens/search_screen.dart';
import 'package:read_pilot/ui/screens/sources_screen.dart';
import 'package:sembast/sembast_memory.dart'
    show Database, databaseFactoryMemory;

BookSource _source(int n, {int kinds = 1}) => BookSource({
  'bookSourceUrl': 'https://source$n.example',
  'bookSourceName': '来源${n.toString().padLeft(2, '0')}',
  'customOrder': n,
  'bookSourceGroup': n == 0 ? '其他' : '常用',
  'exploreUrl': jsonEncode([
    for (var i = 1; i <= kinds; i++) {'title': '分类$i', 'url': '/k$i/{{page}}'},
  ]),
  'ruleExplore': {'bookList': '.book', 'name': 'a@text', 'bookUrl': 'a@href'},
});

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _reveal(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await _reveal(tester, target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _systemBack(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

void main() {
  final source = _source(15, kinds: 48);
  final row = _key('discover-source-${source.id}');
  final category = _key('explore-kind-${source.id}-分类48');
  late Database db;
  late AppController controller;
  late List<Uri> requests;

  setUp(() async {
    db = await databaseFactoryMemory.openDatabase(
      'discover-back-${DateTime.now().microsecondsSinceEpoch}',
    );
    final repository = AppRepository(db);
    await repository.saveSources([
      for (var i = 0; i < 15; i++) _source(i),
      source,
    ]);
    requests = [];
    controller = AppController(
      repository,
      SourceEngine(
        client: MockClient((req) async {
          requests.add(req.url);
          final page = req.url.pathSegments.last;
          return http.Response(
            '<div class="book"><a href="/b$page">书籍$page</a></div>',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
        }),
      ),
    );
    await controller.initialize();
  });
  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  // A route behind the real shell makes an unhandled Back observable without
  // asking the host OS to close the test process.
  Future<void> pumpShell(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 760);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: const Scaffold(body: Text('上一条路由')),
        initialRoute: '/shell',
        routes: {'/shell': (_) => AppShell(controller: controller)},
      ),
    );
    await tester.pumpAndSettle();
    await _tap(tester, _key('nav-1'));
  }

  testWidgets(
    'system Back climbs one layer, retaining filters and both list positions',
    (tester) async {
      await pumpShell(tester);
      await _tap(tester, _key('discover-group-常用'));
      await _reveal(tester, row);
      final rootOffset = Scrollable.of(tester.element(row)).position.pixels;
      expect(rootOffset, greaterThan(0));
      await _tap(tester, row);
      await _reveal(tester, category);
      final categoryOffset = Scrollable.of(
        tester.element(category),
      ).position.pixels;
      expect(categoryOffset, greaterThan(0));
      await _tap(tester, category);
      expect(find.text('书籍1'), findsWidgets);

      await _systemBack(tester);
      expect(category, findsOneWidget);
      expect(
        Scrollable.of(tester.element(category)).position.pixels,
        categoryOffset,
      );
      await _systemBack(tester);
      expect(row, findsOneWidget);
      expect(Scrollable.of(tester.element(row)).position.pixels, rootOffset);
      expect(_key('discover-source-https://source0.example'), findsNothing);
      await _systemBack(tester);
      expect(find.text('上一条路由'), findsOneWidget);
    },
  );

  testWidgets(
    'pushed details, search and management keep their own route Back',
    (tester) async {
      await pumpShell(tester);
      await _tap(tester, _key('discover-sources'));
      expect(find.byType(SourcesScreen), findsOneWidget);
      await _systemBack(tester);
      await _tap(tester, row);
      await _tap(tester, _key('discover-detail-search'));
      expect(find.byType(SearchScreen), findsOneWidget);
      await _systemBack(tester);
      expect(_key('discover-detail-back'), findsOneWidget);
      await _tap(tester, category);
      await _tap(tester, _key('discover-page-more'));
      await _tap(tester, find.text('书籍2').last);
      expect(find.byType(BookDetails), findsOneWidget);
      await _systemBack(tester);
      expect(find.text('书籍1'), findsWidgets);
      expect(find.text('书籍2'), findsWidgets);
      expect(requests.map((url) => url.path), ['/k48/1', '/k48/2']);
    },
  );

  testWidgets(
    'system Back returns to the selected source and kind in content mode',
    (tester) async {
      await tester.runAsync(
        () => controller.saveExploreSelection(
          ExploreMainSelection(
            showContent: true,
            sourceUrl: source.id,
            kindKeyBySource: {source.id: source.exploreKindSet.kinds.last.key},
          ),
        ),
      );
      await pumpShell(tester);
      await _tap(tester, _key('discover-kind-open'));
      expect(find.text('书籍1'), findsWidgets);
      await _systemBack(tester);
      expect(
        tester
            .widget<DropdownButton<String>>(_key('discover-source-select'))
            .value,
        source.id,
      );
      expect(find.text('浏览“分类48”'), findsOneWidget);
      expect(_key('discover-detail-back'), findsNothing);
      await _systemBack(tester);
      expect(find.text('上一条路由'), findsOneWidget);
    },
  );

  // Coordinates are logical screen pixels on the 390-wide Android surface.
  const rightEdge = Offset(388, 340);
  const inward = Offset(-105, 3);
  Future<void> swipe(WidgetTester t, Offset start, Offset delta) async {
    await t.dragFrom(start, delta);
    await t.pumpAndSettle();
  }

  testWidgets('Android touch-only Back unwinds details, results and source', (
    tester,
  ) async {
    await pumpShell(tester);
    await _tap(tester, row);
    await _tap(tester, category);
    await _tap(tester, _key('discover-page-more'));
    await _tap(tester, find.text('书籍2').last);
    final drag = await tester.startGesture(rightEdge);
    await drag.moveBy(inward);
    await tester.pumpAndSettle();
    expect(find.byType(BookDetails), findsOneWidget, reason: 'not before UP');
    await drag.up();
    await tester.pumpAndSettle();
    expect(find.byType(BookDetails), findsNothing);
    expect(find.text('书籍2'), findsWidgets);
    await swipe(tester, rightEdge, inward);
    expect(category, findsOneWidget);
    await swipe(tester, const Offset(2, 340), const Offset(104, 3));
    expect(row, findsOneWidget);
    await swipe(tester, rightEdge, inward);
    expect(row, findsOneWidget, reason: 'the discover root has no fallback');
    expect(requests.map((url) => url.path), ['/k48/1', '/k48/2']);
  });

  testWidgets('fallback rejects ordinary touches and does not steal scrolls', (
    tester,
  ) async {
    await pumpShell(tester);
    await _tap(tester, row);
    final back = _key('discover-detail-back');
    await swipe(tester, const Offset(345, 340), inward);
    await swipe(tester, rightEdge, const Offset(-22, 0));
    await swipe(tester, const Offset(373, 340), const Offset(14, 0));
    await tester.tapAt(rightEdge);
    await tester.pumpAndSettle();
    expect(back, findsOneWidget);
    final kind = _key('explore-kind-${source.id}-分类1');
    final scroll = Scrollable.of(tester.element(kind)).position;
    await swipe(tester, rightEdge, const Offset(-8, -145));
    expect(scroll.pixels, greaterThan(0));
    expect(back, findsOneWidget);
    // A mostly vertical drag cannot turn into a back gesture late in the path.
    final turn = await tester.startGesture(rightEdge);
    await turn.moveBy(const Offset(0, -40));
    await turn.moveBy(const Offset(-145, 0));
    await turn.up();
    final cancelled = await tester.startGesture(rightEdge);
    await cancelled.moveBy(inward);
    await cancelled.cancel();
    final first = await tester.startGesture(rightEdge);
    final second = await tester.startGesture(const Offset(170, 300));
    await second.up();
    await first.moveBy(inward);
    await first.up();
    await tester.pumpAndSettle();
    expect(back, findsOneWidget);
  });

  testWidgets('a horizontal child still scrolls even from the edge', (t) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    var backs = 0;
    await t.pumpWidget(
      MaterialApp(
        home: DiscoveryEdgeBack(
          onBack: () => backs++,
          child: ListView(
            controller: scroll,
            scrollDirection: Axis.horizontal,
            children: const [SizedBox(width: 3000)],
          ),
        ),
      ),
    );
    final right = t.getTopRight(find.byType(ListView)).dx;
    await swipe(t, Offset(right - 2, 120), inward);
    expect(scroll.offset, greaterThan(0));
    expect(backs, 0);
  });

  testWidgets('native Back and the same touch never advance two layers', (
    tester,
  ) async {
    await pumpShell(tester);
    await _tap(tester, row);
    await _tap(tester, category);
    // Native delivery during a drag supersedes the original touch target.
    final drag = await tester.startGesture(rightEdge);
    await drag.moveBy(inward);
    await tester.binding.handlePopRoute();
    await drag.up();
    await tester.pumpAndSettle();
    expect(category, findsOneWidget);
    await _tap(tester, category);
    await _tap(tester, find.text('书籍1').last);
    // Some embeddings finish the touch just before delivering route Back.
    final end = await tester.startGesture(rightEdge);
    await end.moveBy(inward);
    await end.up();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(BookDetails), findsNothing);
    expect(_key('discover-page-back'), findsOneWidget);
  });

  testWidgets('Android leaves the system-reserved edge to native Back', (
    tester,
  ) async {
    tester.view.systemGestureInsets = const FakeViewPadding(right: 20);
    addTearDown(tester.view.resetSystemGestureInsets);
    await pumpShell(tester);
    await _tap(tester, row);
    await _tap(tester, category);
    await swipe(tester, rightEdge, inward);
    expect(_key('discover-page-back'), findsOneWidget);
    await _systemBack(tester);
    expect(category, findsOneWidget);
    // The other side is not reserved and remains usable immediately.
    await swipe(tester, const Offset(2, 340), const Offset(105, 0));
    expect(row, findsOneWidget);
  });

  testWidgets('non-Android discovery has no custom touch Back', (tester) async {
    await pumpShell(tester);
    await _tap(tester, row);
    await swipe(tester, rightEdge, inward);
    expect(_key('discover-detail-back'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('hidden Discover does not install touch Back on shelf details', (
    tester,
  ) async {
    await pumpShell(tester);
    await _tap(tester, row);
    await _tap(tester, category);
    await _tap(tester, _key('nav-0'));
    await swipe(tester, rightEdge, inward);
    await _tap(tester, find.byTooltip('浮生六记的更多操作'));
    await _tap(tester, find.text('书籍信息'));
    await swipe(tester, rightEdge, inward);
    expect(find.byType(BookDetails), findsOneWidget);
    await _systemBack(tester);
    await _tap(tester, _key('book-public-fusheng'));
    await swipe(tester, rightEdge, inward);
    expect(find.byType(ReaderScreen), findsOneWidget);
    await _systemBack(tester);
    await _tap(tester, _key('nav-1'));
    expect(_key('discover-page-back'), findsOneWidget);
  });

  testWidgets(
    'a mounted hidden Discover page does not take Back from another tab',
    (tester) async {
      await pumpShell(tester);
      await _tap(tester, row);
      await _tap(tester, category);
      await _tap(tester, _key('nav-0'));
      await _tap(tester, _key('shelf-select'));
      await _systemBack(tester);
      expect(_key('shelf-title'), findsOneWidget);
      await _tap(tester, _key('nav-1'));
      expect(find.text('书籍1'), findsWidgets);
      await _tap(tester, _key('nav-2'));
      await _systemBack(tester);
      expect(find.text('上一条路由'), findsOneWidget);
    },
  );
}

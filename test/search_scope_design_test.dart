import 'dart:async';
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
import 'package:read_pilot/services/source_runtime/source_search_scheduler.dart';
import 'package:read_pilot/ui/screens/discover_screen.dart';
import 'package:read_pilot/ui/screens/search_screen.dart';
import 'package:read_pilot/ui/screens/sources_screen.dart';
import 'package:sembast/sembast_memory.dart'
    show Database, databaseFactoryMemory;

BookSource _source(String name, String group, {bool enabled = true}) =>
    BookSource({
      'bookSourceUrl': 'https://$name.example',
      'bookSourceName': name,
      'bookSourceGroup': group,
      'enabled': enabled,
      'searchUrl': '/search?q={{key}}',
      'ruleSearch': {
        'bookList': '.book',
        'name': 'a@text',
        'bookUrl': 'a@href',
      },
    });

Finder key(String value) => find.byKey(ValueKey(value));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final a = _source('alpha', '甲组');
  final b = _source('beta', '乙组');
  final c = _source('gamma', '甲组');
  final disabled = _source('offline', '停用组', enabled: false);
  late Database db;
  late AppController controller;
  late List<Uri> requests;
  int? holdRequest;
  late Completer<void> release;

  setUp(() async {
    db = await databaseFactoryMemory.openDatabase(
      'scope-${DateTime.now().microsecondsSinceEpoch}',
    );
    requests = [];
    holdRequest = null;
    release = Completer<void>();
    final repository = AppRepository(db);
    await repository.saveSources([a, b, c, disabled]);
    controller = AppController(
      repository,
      SourceEngine(
        client: MockClient((request) async {
          requests.add(request.url);
          final held = requests.length == holdRequest;
          if (held) await release.future;
          return http.Response(
            '<div class="book"><a href="/b">${held ? 'stale' : request.url.host}</a></div>',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
        }),
      ),
      sourceSearchScheduler: const SourceSearchScheduler(maxConcurrent: 1),
    );
    await controller.initialize();
  });
  tearDown(() async {
    if (!release.isCompleted) release.complete();
    controller.dispose();
    await db.close();
  });

  Future<void> pumpSearch(
    WidgetTester tester, {
    BookSource? source,
    String query = '',
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: SearchScreen(
          controller: controller,
          initialQuery: query,
          source: source,
          onDetails: (_) {},
          onManageSources: () {},
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> waitForRequests(WidgetTester tester, int count) async {
    for (var i = 0; i < 25 && requests.length < count; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pump();
    expect(requests, hasLength(count));
  }

  Future<void> tap(WidgetTester tester, String id) async {
    await tester.tap(key(id));
    await tester.pumpAndSettle();
  }

  test(
    'empty allowlist and disabled source ID never reach the transport',
    () async {
      expect(await controller.searchSources('book', sourceIds: {}), isEmpty);
      expect(
        await controller.searchSources('book', sourceIds: {disabled.id}),
        isEmpty,
      );
      expect(requests, isEmpty);
    },
  );

  testWidgets(
    'phone exposes source details and filters without any network work',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(home: SourcesScreen(controller: controller)),
      );
      await tester.pumpAndSettle();
      expect(key('source-edit-${a.id}'), findsNothing);
      await tap(tester, 'source-name-${a.id}');
      expect(key('source-edit-${a.id}'), findsOneWidget);
      await tap(tester, 'source-name-${a.id}');
      await tap(tester, 'source-tools-toggle');
      await tap(tester, 'source-search-toggle');
      await tester.enterText(key('source-search'), 'beta');
      await tester.pump();
      expect(key('source-name-${a.id}'), findsNothing);
      expect(key('source-name-${b.id}'), findsOneWidget);
      expect(requests, isEmpty);
    },
  );

  testWidgets(
    'single-source entry restricts actual HTTP and cancel never applies a draft',
    (tester) async {
      await pumpSearch(tester, source: a, query: 'book');
      await tester.pumpAndSettle();
      expect(requests.map((u) => u.host), ['alpha.example']);
      await tap(tester, 'search-scope');
      await tap(tester, 'search-scope-source-${b.id}');
      await tap(tester, 'search-scope-cancel');
      expect(requests, hasLength(1));
      expect(
        find.descendant(
          of: key('search-scope-trigger'),
          matching: find.text('alpha'),
        ),
        findsOneWidget,
      );
      await tap(tester, 'search-scope');
      await tap(tester, 'search-scope-tab-groups');
      expect(key('search-scope-group-停用组'), findsNothing);
      await tap(tester, 'search-scope-group-甲组');
      await tap(tester, 'search-scope-done');
      expect(
        requests.skip(1).map((u) => u.host),
        unorderedEquals(['alpha.example', 'gamma.example']),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'stop holds delivered results; resume retries unfinished sources only',
    (tester) async {
      holdRequest = 2;
      await pumpSearch(tester, query: 'book');
      await waitForRequests(tester, 2);
      final delivered = requests.first.host;
      final interrupted = requests.last.host;
      expect(find.text(delivered), findsWidgets);
      await tap(tester, 'search-stop');
      expect(find.textContaining('1/3'), findsOneWidget);
      expect(find.text(delivered), findsWidgets);
      release.complete();
      await tester.pump();
      expect(find.text('stale'), findsNothing);
      expect(requests, hasLength(2));
      await tap(tester, 'search-resume');
      expect(requests, hasLength(4));
      expect(requests.where((u) => u.host == delivered), hasLength(1));
      expect(requests.where((u) => u.host == interrupted), hasLength(2));
      expect(find.textContaining('3/3'), findsOneWidget);
      expect(find.text(delivered), findsWidgets);
      expect(find.text('stale'), findsNothing);
    },
  );

  testWidgets(
    'applying scope mid-flight cancels old queue and ignores its late response',
    (tester) async {
      holdRequest = 1;
      await pumpSearch(tester, query: 'book');
      await waitForRequests(tester, 1);
      final chosen = requests.single.host == 'beta.example' ? a : b;
      // A bounded pump advances the sheet without settling the active search.
      for (final id in [
        'search-scope',
        'search-scope-tab-sources',
        'search-scope-source-${chosen.id}',
        'search-scope-done',
      ]) {
        await tester.tap(key(id));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
      }
      release.complete();
      await tester.pumpAndSettle();
      expect(requests.map((u) => u.host).skip(1), [Uri.parse(chosen.id).host]);
      expect(find.text('stale'), findsNothing);
      expect(find.textContaining('1/1'), findsOneWidget);
    },
  );

  testWidgets(
    'disabled-only discovery retains search, source management and local import in content mode',
    (tester) async {
      await tester.runAsync(() async {
        for (final source in [a, b, c]) {
          await controller.setSourceEnabled(source, false);
        }
        await controller.saveExploreSelection(
          const ExploreMainSelection(showContent: true),
        );
      });
      var imports = 0;
      var manages = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DiscoverScreen(
              controller: controller,
              onDetails: (_) {},
              onSources: () => manages++,
              onImport: () => imports++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(key('discover-search-field'), findsOneWidget);
      await tester.tap(find.text('书源管理'));
      await tester.tap(find.text('导入本地书籍'));
      expect([manages, imports], [1, 1]);
      await tester.enterText(key('discover-search-field'), 'book');
      await tap(tester, 'discover-search-submit');
      expect(find.text('仅搜索本地'), findsOneWidget);
      expect(requests, isEmpty);
    },
  );

  testWidgets(
    'JSON preview counts new, installed and invalid; default commit preserves duplicate',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(home: SourcesScreen(controller: controller)),
      );
      await tap(tester, 'import-source');
      await tap(tester, 'source-mode-text');
      await tester.enterText(
        key('source-json'),
        jsonEncode([
          a.toJson()..['bookSourceName'] = 'must not overwrite',
          _source('delta', '甲组').toJson(),
          {'bookSourceUrl': 'not-http', 'bookSourceName': 'invalid'},
        ]),
      );
      await tap(tester, 'source-import');
      expect(find.text('新增 1'), findsOneWidget);
      expect(find.text('重复 1'), findsOneWidget);
      expect(find.text('跳过 1'), findsOneWidget);
      expect(
        tester
            .widget<CheckboxListTile>(key('source-preview-select-${a.id}'))
            .value,
        isFalse,
      );
      expect(find.text('导入选中来源（1）'), findsOneWidget);
      await tap(tester, 'source-preview-import');
      expect(controller.sources.where((s) => s.name == 'delta'), hasLength(1));
      expect(controller.sources.singleWhere((s) => s.id == a.id).name, a.name);
      expect(requests, isEmpty);
    },
  );
}

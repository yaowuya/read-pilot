import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/services/rss_feed.dart';
import 'package:read_pilot/services/rss_source_importer.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/services/source_runtime/source_transport.dart';
import 'package:read_pilot/ui/components/rss_feed_sheet.dart';
import 'package:read_pilot/ui/components/rss_source_import_dialog.dart';
import 'package:sembast/sembast_memory.dart';

const _definitions = '''
[
  {"sourceName":"本地新闻","sourceUrl":"https://feeds.example.test/news.xml"},
  {"sourceName":"本地科技","sourceUrl":"https://feeds.example.test/tech.xml",
   "ruleArticles":"@CSS:article","ruleTitle":"@CSS:h2@text"}
]
''';
const _newsUrl = 'https://feeds.example.test/news.xml';
const _ruledUrl = 'https://fixture.invalid/index';
const _ruledDefinition = r'''
{
  "sourceName":"示例杂志",
  "sourceUrl":"https://fixture.invalid/index",
  "sortUrl":"公告::/announcements\n新闻::/news/1",
  "ruleArticles":"@CSS:.article",
  "ruleTitle":"@CSS:a@text",
  "rulePubDate":"@CSS:time@text",
  "ruleDescription":"@CSS:p@html",
  "ruleLink":"@CSS:a@href",
  "ruleNextPage":"@CSS:a.next@href",
  "ruleContent":"@CSS:main@html"
}
''';
const _rss = '''
<rss version="2.0">
  <channel>
    <title>Fixture feed</title>
    <item><title>Fixture article</title><description>Plain summary</description></item>
  </channel>
</rss>
''';

void main() {
  testWidgets('only saves checked definitions after explicit confirmation', (
    tester,
  ) async {
    final database = (await tester.runAsync(
      () => databaseFactoryMemory.openDatabase('rss-import-dialog'),
    ))!;
    addTearDown(database.close);
    final repository = AppRepository(database);
    final controller = AppController(repository, SourceEngine());
    addTearDown(controller.dispose);
    final definitions = RssSourceImporter.parse(_definitions);
    int? confirmed;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () async {
                confirmed = await showDialog<int>(
                  context: context,
                  builder: (_) => RssSourceImportDialog(
                    controller: controller,
                    sources: definitions,
                  ),
                );
              },
              child: const Text('打开预览'),
            ),
          ),
        ),
      ),
    );

    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await tap('打开预览');
    expect(find.text('本地新闻'), findsOneWidget);
    expect(find.text(_newsUrl), findsOneWidget);
    expect(find.text('标准 RSS / Atom'), findsOneWidget);
    expect(find.text('声明式规则'), findsOneWidget);
    expect(await tester.runAsync(repository.rssSources), isEmpty);
    await tap('取消');
    expect(await tester.runAsync(repository.rssSources), isEmpty);
    expect(confirmed, isNull);

    await tap('打开预览');
    await tap('本地科技');
    expect(await tester.runAsync(repository.rssSources), isEmpty);
    await tap('导入选中');
    expect(confirmed, 1);
    final saved = (await tester.runAsync(repository.rssSources))!;
    expect(saved.map((definition) => definition.sourceUrl), [_newsUrl]);
    expect(await tester.runAsync(repository.sources), isEmpty);
  });

  testWidgets('choosing a saved feed fills its address without loading it', (
    tester,
  ) async {
    final database = (await tester.runAsync(
      () => databaseFactoryMemory.openDatabase('rss-feed-picker'),
    ))!;
    addTearDown(database.close);
    final repository = AppRepository(database);
    await tester.runAsync(
      () => repository.saveRssSources(RssSourceImporter.parse(_definitions)),
    );
    final requested = <Uri>[];
    final loader = RssFeedLoader(
      transport: SourceTransport(
        client: MockClient((request) async {
          requested.add(request.url);
          return http.Response(
            _rss,
            200,
            headers: {'content-type': 'application/rss+xml; charset=utf-8'},
          );
        }),
      ),
    );
    addTearDown(loader.close);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RssFeedSheet(repository: repository, loader: loader),
        ),
      ),
    );
    expect(requested, isEmpty);
    final input = find.byKey(const Key('rss-url'));
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);

    await tester.tap(find.text('已保存的订阅'));
    await tester.pumpAndSettle();
    expect(find.text('本地新闻'), findsOneWidget);
    expect(find.text(_newsUrl), findsOneWidget);
    expect(requested, isEmpty);

    await tester.tap(find.text('本地新闻'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input).controller!.text, _newsUrl);
    expect(requested, isEmpty);
    expect(find.text('Fixture article'), findsNothing);

    await tester.tap(find.byKey(const Key('rss-load')));
    await tester.pumpAndSettle();
    expect(requested, [Uri.parse(_newsUrl)]);
    expect(find.text('Fixture feed'), findsOneWidget);
    expect(find.text('Fixture article'), findsOneWidget);
    await tester.tap(find.text('Fixture article'));
    await tester.pumpAndSettle();
    expect(find.text('Plain summary'), findsOneWidget);
  });

  testWidgets('reads one category page or article at a time on demand', (
    tester,
  ) async {
    final database = (await tester.runAsync(
      () => databaseFactoryMemory.openDatabase('rss-rule-feed'),
    ))!;
    addTearDown(database.close);
    final repository = AppRepository(database);
    final requested = <Uri>[];
    const xmlHeaders = {'content-type': 'application/rss+xml; charset=utf-8'};
    var nextPageAttempts = 0;
    final loader = RssFeedLoader(
      transport: SourceTransport(
        client: MockClient((request) async {
          requested.add(request.url);
          expect(request.method, 'GET');
          if (request.url.path == '/feed.xml') {
            return http.Response(_rss, 200, headers: xmlHeaders);
          }
          if (request.url.path == '/news/2' && nextPageAttempts++ == 0) {
            return http.Response('', 503);
          }
          final body = switch (request.url.path) {
            '/news/1' =>
              '''
<div class="article">
  <a href="/stories/local">Local story</a>
  <time>2026-12-05</time>
  <p><b>Local summary</b></p>
</div>
<a class="next" href="/news/2">Continue</a>
''',
            '/news/2' =>
              '''
<div class="article"><a href="/stories/local">Repeated story</a></div>
<div class="article"><a href="/stories/weekly">Weekly story</a></div>
''',
            '/stories/local' =>
              '''
<main><p>Local body</p><script>Hidden script</script></main>
''',
            _ => fail('Unexpected request to ${request.url}'),
          };
          return http.Response(
            body,
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
        }),
      ),
    );
    addTearDown(loader.close);
    await tester.runAsync(
      () =>
          repository.saveRssSources(RssSourceImporter.parse(_ruledDefinition)),
    );
    expect(requested, isEmpty);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RssFeedSheet(repository: repository, loader: loader),
        ),
      ),
    );
    expect(requested, isEmpty);

    Future<void> tap(String label) async {
      final target = find.text(label);
      expect(target, findsWidgets);
      await tester.ensureVisible(target.last);
      await tester.tap(target.last);
      await tester.pumpAndSettle();
    }

    await tap('已保存的订阅');
    expect(requested, isEmpty);
    await tap('示例杂志');
    final input = find.byKey(const Key('rss-url'));
    expect(tester.widget<TextField>(input).controller!.text, _ruledUrl);
    expect(requested, isEmpty);
    await tap('公告');
    await tap('新闻');
    expect(requested, isEmpty);
    expect(find.text('读取正文'), findsNothing);

    await tap('读取');
    final firstPage = Uri.parse('https://fixture.invalid/news/1');
    final secondPage = Uri.parse('https://fixture.invalid/news/2');
    expect(requested, [firstPage]);
    expect(find.text('Local story'), findsOneWidget);
    expect(find.text('2026-12-05'), findsOneWidget);
    expect(find.text('Local summary'), findsNothing);
    expect(find.text('读取正文'), findsNothing);

    await tap('下一页');
    expect(requested, [firstPage, secondPage]);
    expect(find.text('书源返回 HTTP 503。'), findsOneWidget);
    expect(find.text('Local story'), findsOneWidget);
    expect(find.text('Weekly story'), findsNothing);
    await tester.tap(find.byTooltip('关闭错误提示'));
    await tester.pumpAndSettle();

    await tap('下一页');
    expect(requested, [firstPage, secondPage, secondPage]);
    expect(find.text('Local story'), findsOneWidget);
    expect(find.text('Repeated story'), findsNothing);
    expect(find.text('Weekly story'), findsOneWidget);
    expect(find.text('下一页'), findsNothing);

    await tap('Local story');
    expect(find.text('Local summary'), findsOneWidget);
    final pages = [firstPage, secondPage, secondPage];
    expect(requested, pages);
    await tap('读取正文');
    final article = Uri.parse('https://fixture.invalid/stories/local');
    expect(requested, [...pages, article]);
    expect(find.text('Local body'), findsOneWidget);
    expect(find.text('Hidden script'), findsNothing);

    final manual = Uri.parse('https://manual.invalid/feed.xml');
    await tester.enterText(input, manual.toString());
    await tester.pumpAndSettle();
    expect(requested, [...pages, article]);
    expect(find.text('新闻'), findsNothing);
    expect(find.text('Local story'), findsNothing);
    expect(find.text('读取正文'), findsNothing);
    await tap('读取');
    expect(requested, [...pages, article, manual]);
    expect(find.text('Fixture article'), findsOneWidget);
    expect(find.text('Local story'), findsNothing);
  });

  testWidgets('malformed category errors fit a short enlarged viewport', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    final longCategory = '分类' * 128;
    final database = (await tester.runAsync(
      () => databaseFactoryMemory.openDatabase('rss-invalid-categories'),
    ))!;
    addTearDown(database.close);
    final repository = AppRepository(database);
    await tester.runAsync(
      () => repository.saveRssSources(
        RssSourceImporter.parse('''
{"sourceName":"格式错误的订阅","sourceUrl":"https://fixture.invalid/feed.xml",
 "sortUrl":"$longCategory::https://other.invalid/"}
'''),
      ),
    );
    final requested = <Uri>[];
    final loader = RssFeedLoader(
      transport: SourceTransport(
        client: MockClient((request) async {
          requested.add(request.url);
          return http.Response(_rss, 200);
        }),
      ),
    );
    addTearDown(loader.close);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(
          body: RssFeedSheet(repository: repository, loader: loader),
        ),
      ),
    );
    await tester.tap(find.text('已保存的订阅'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('格式错误的订阅'));
    await tester.pumpAndSettle();

    tester.view.physicalSize = const Size(390, 320);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining(longCategory), findsOneWidget);
    final load = find.byKey(const Key('rss-load'));
    final url = find.byKey(const Key('rss-url'));
    await tester.scrollUntilVisible(
      url,
      100,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.widget<FilledButton>(load).onPressed, isNull);
    await tester.tap(url);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(requested, isEmpty);
    expect(find.text('这份订阅没有条目。'), findsNothing);
  });

  testWidgets('cancelling or closing aborts reading and ignores late results', (
    tester,
  ) async {
    final pending = <Completer<http.StreamedResponse>>[];
    var aborted = 0;
    final loader = RssFeedLoader(
      transport: SourceTransport(
        client: MockClient.streaming((request, _) {
          unawaited(
            (request as http.Abortable).abortTrigger!.then<void>((_) {
              aborted++;
            }),
          );
          final response = Completer<http.StreamedResponse>();
          pending.add(response);
          return response.future;
        }),
      ),
    );
    addTearDown(loader.close);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                builder: (_) => RssFeedSheet(loader: loader),
              ),
              child: const Text('打开订阅'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开订阅'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('rss-url')),
      'https://fixture.invalid/feed.xml',
    );
    final load = find.byKey(const Key('rss-load'));
    await tester.tap(load);
    await tester.pumpAndSettle();
    expect(pending, hasLength(1));
    await tester.tap(find.text('取消读取'));
    await tester.pumpAndSettle();
    expect(aborted, 1);
    expect(find.text('已取消读取。'), findsOneWidget);

    http.StreamedResponse lateFeed() => http.StreamedResponse(
      Stream.value(_rss.codeUnits),
      200,
      headers: {'content-type': 'application/rss+xml; charset=utf-8'},
    );

    await tester.tap(load);
    await tester.pumpAndSettle();
    expect(pending, hasLength(2));
    pending.first.complete(lateFeed());
    await tester.pumpAndSettle();
    expect(find.text('Fixture article'), findsNothing);
    expect(find.text('读取中…'), findsOneWidget);
    expect(find.text('已取消读取。'), findsNothing);

    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(aborted, 2);
    pending.last.complete(lateFeed());
    await tester.pumpAndSettle();
    expect(find.byType(RssFeedSheet), findsNothing);
    expect(find.text('Fixture article'), findsNothing);
    expect(find.byKey(const Key('operation-error')), findsNothing);
  });
}

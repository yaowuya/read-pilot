import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book_source.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/services/source_import_service.dart';
import 'package:read_pilot/ui/components/source_debug_sheet.dart';
import 'package:sembast/sembast_memory.dart';

BookSource _source({String? exploreUrl}) {
  const bookListRules = {
    'bookList': '@CSS:.book',
    'name': '@CSS:a@text',
    'bookUrl': '@CSS:a@href',
  };
  return BookSource({
    'bookSourceName': '调试测试书源',
    'bookSourceUrl': 'https://debug.example',
    'enabledExplore': false,
    'searchUrl': '/search?q={{key}}',
    'exploreUrl': ?exploreUrl,
    'ruleSearch': bookListRules,
    'ruleExplore': bookListRules,
    'ruleBookInfo': {'tocUrl': '@CSS:.toc@href'},
    'ruleToc': {
      'chapterList': '@CSS:.chapter',
      'chapterName': '@CSS:a@text',
      'chapterUrl': '@CSS:a@href',
    },
    'ruleContent': {'content': '@CSS:.content@html'},
  });
}

http.Response _page(String body) => http.Response(
  body,
  200,
  headers: {'content-type': 'text/html; charset=utf-8'},
);

http.StreamedResponse _streamedPage(String body) {
  final response = _page(body);
  return http.StreamedResponse(
    Stream.value(response.bodyBytes),
    response.statusCode,
    headers: response.headers,
  );
}

Future<void> _openSheet(
  WidgetTester tester,
  BookSource source,
  http.Client client,
) async {
  final database = await tester.runAsync(
    () => databaseFactoryMemory.openDatabase('source-debug-sheet'),
  );
  addTearDown(database!.close);
  final controller = AppController(
    AppRepository(database),
    SourceEngine(client: client),
    sourceImportService: SourceImportService(
      client: MockClient((request) async => fail('Unexpected import request')),
    ),
  );
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showModalBottomSheet<void>(
              context: context,
              isScrollControlled: true,
              showDragHandle: true,
              constraints: const BoxConstraints(maxWidth: 560),
              builder: (_) =>
                  SourceDebugSheet(controller: controller, source: source),
            ),
            child: const Text('打开调试'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开调试'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('shows a bounded, plain-text preview of the latest HTTP action', (
    tester,
  ) async {
    const markup = '<script>debugPreview()</script><p>原文</p>';
    final responseBody = '$markup${'界' * 2500}omitted-tail';
    final client = MockClient(
      (_) async => http.Response.bytes(
        utf8.encode(responseBody),
        200,
        headers: {
          'content-type': 'text/html; charset=utf-8; token=response-parameter',
          'set-cookie': 'session=response-cookie',
        },
      ),
    );
    await _openSheet(
      tester,
      _source().withFields({
        'searchUrl':
            '/search?q=query-marker#fragment-marker,'
            '{"method":"POST","body":"private-body","headers":'
            '{"content-type":"text/plain; token=request-parameter",'
            '"authorization":"Bearer auth-marker","cookie":"session=cookie-marker",'
            '"x-secret":"custom-marker"}}',
      }),
      client,
    );
    expect(find.textContaining('HTTP 请求'), findsNothing);

    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    final traceTile = find.text('HTTP 请求（1）');
    expect(traceTile, findsOneWidget);
    await tester.tap(traceTile);
    await tester.pumpAndSettle();
    final requestTile = find.text('POST https://debug.example/search');
    expect(requestTile, findsOneWidget);
    expect(find.textContaining(RegExp(r'HTTP 200 · \d+ ms')), findsOneWidget);
    expect(find.textContaining('请求体 12 B · text/plain'), findsOneWidget);
    expect(
      find.textContaining(
        '响应体 ${utf8.encode(responseBody).length} B · text/html',
      ),
      findsOneWidget,
    );

    await tester.tap(requestTile);
    await tester.pumpAndSettle();
    expect(find.text('响应正文预览（已截断）'), findsOneWidget);
    expect(
      tester.widget<SelectableText>(find.byType(SelectableText)).data,
      startsWith(markup),
    );
    for (final secret in [
      'query-marker',
      'fragment-marker',
      'private-body',
      'auth-marker',
      'cookie-marker',
      'custom-marker',
      'request-parameter',
      'response-parameter',
      'response-cookie',
      'omitted-tail',
    ]) {
      expect(find.textContaining(secret), findsNothing);
    }
  });

  testWidgets(
    'a selected discover category leads to catalog and chapter text',
    (tester) async {
      final paths = <String>[];
      final client = MockClient((request) async {
        paths.add(request.url.path);
        return switch (request.url.path) {
          '/discover/new' => _page(
            '<div class="book"><a href="/detail">新分类小说</a></div>',
          ),
          '/detail' => _page('<a class="toc" href="/toc">目录</a>'),
          '/toc' => _page(
            '<div class="chapter"><a href="/chapter">目录首章</a></div>',
          ),
          '/chapter' => _page(
            '<article class="content"><p>用于调试的正文段落。</p></article>',
          ),
          _ => fail('Unexpected request ${request.url}'),
        };
      });
      await _openSheet(
        tester,
        _source(
          exploreUrl: '热门::/discover/popular\n新书::/discover/new?page={{page}}',
        ).withFields({'searchUrl': null, 'ruleSearch': null}),
        client,
      );

      expect(paths, isEmpty);
      await tester.tap(find.text('热门'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('新书').last);
      await tester.pumpAndSettle();
      expect(paths, isEmpty);
      await tester.tap(find.text('发现'));
      await tester.pumpAndSettle();
      expect(find.text('发现「新书」'), findsOneWidget);
      expect(find.text('找到 1 本'), findsOneWidget);
      expect(find.text('HTTP 请求（1）'), findsOneWidget);

      await tester.tap(find.text('新分类小说'));
      await tester.pumpAndSettle();
      expect(find.text('目录 1 章'), findsOneWidget);
      expect(find.text('HTTP 请求（2）'), findsOneWidget);
      await tester.tap(find.text('目录首章'));
      await tester.pumpAndSettle();
      expect(find.text('用于调试的正文段落。'), findsOneWidget);
      expect(find.text('HTTP 请求（1）'), findsOneWidget);
      expect(paths, ['/discover/new', '/detail', '/toc', '/chapter']);
    },
  );

  testWidgets(
    'stopping discovery aborts its request and allows a fresh search',
    (tester) async {
      final discoveryResponse = Completer<http.StreamedResponse>();
      final searchResponse = Completer<http.StreamedResponse>();
      var discoverySent = false;
      var discoveryAborted = false;
      var searchSent = false;
      final client = MockClient.streaming((request, _) async {
        switch (request.url.path) {
          case '/discover/slow':
            discoverySent = true;
            unawaited(
              (request as http.Abortable).abortTrigger!.then((_) {
                discoveryAborted = true;
              }),
            );
            return discoveryResponse.future;
          case '/search':
            searchSent = true;
            return searchResponse.future;
          default:
            fail('Unexpected request ${request.url}');
        }
      });
      await _openSheet(
        tester,
        _source(exploreUrl: '新书::/discover/slow'),
        client,
      );

      await tester.tap(find.text('发现'));
      await tester.pumpAndSettle();
      expect(discoverySent, isTrue);
      expect(discoveryAborted, isFalse);
      await tester.tap(find.text('停止'));
      await tester.pump();
      expect(discoveryAborted, isTrue);
      expect(find.text('已停止调试。'), findsOneWidget);
      expect(find.text('书源请求已取消。'), findsNothing);

      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      expect(searchSent, isTrue);
      discoveryResponse.complete(
        _streamedPage('<div class="book"><a href="/late">过期结果</a></div>'),
      );
      await tester.pump();
      expect(find.text('过期结果'), findsNothing);
      expect(find.text('进行中…'), findsOneWidget);

      searchResponse.complete(
        _streamedPage('<div class="book"><a href="/fresh">新的搜索结果</a></div>'),
      );
      await tester.pumpAndSettle();
      expect(find.text('新的搜索结果'), findsOneWidget);
      expect(find.text('过期结果'), findsNothing);
      await tester.tap(find.text('HTTP 请求（1）'));
      await tester.pumpAndSettle();
      expect(find.text('GET https://debug.example/search'), findsOneWidget);
      expect(
        find.text('GET https://debug.example/discover/slow'),
        findsNothing,
      );
    },
  );

  testWidgets('dismissing the sheet aborts a pending chapter immediately', (
    tester,
  ) async {
    final chapterResponse = Completer<http.StreamedResponse>();
    var chapterSent = false;
    var chapterAborted = false;
    final client = MockClient.streaming((request, _) async {
      switch (request.url.path) {
        case '/search':
          return _streamedPage(
            '<div class="book"><a href="/detail">测试小说</a></div>',
          );
        case '/detail':
          return _streamedPage(
            '<div class="chapter"><a href="/chapter">测试首章</a></div>',
          );
        case '/chapter':
          chapterSent = true;
          unawaited(
            (request as http.Abortable).abortTrigger!.then((_) {
              chapterAborted = true;
            }),
          );
          return chapterResponse.future;
        default:
          fail('Unexpected request ${request.url}');
      }
    });
    await _openSheet(tester, _source(), client);
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('测试小说'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('测试首章'));
    await tester.pumpAndSettle();
    expect(chapterSent, isTrue);
    expect(chapterAborted, isFalse);

    await tester.tapAt(const Offset(10, 10));
    await tester.pump();
    expect(chapterAborted, isTrue);
    chapterResponse.completeError(StateError('Late chapter response'));
    await tester.pumpAndSettle();
    expect(find.byType(SourceDebugSheet), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final (exploreUrl, status) in <(String?, String)>[
    (null, '这条书源没有可用的发现分类。'),
    ('@webjs:[]', '当前版本无法加载'),
  ]) {
    testWidgets('unavailable discover categories show "$status"', (
      tester,
    ) async {
      await _openSheet(
        tester,
        _source(exploreUrl: exploreUrl),
        MockClient(
          (request) async => fail('Unexpected request ${request.url}'),
        ),
      );

      expect(find.textContaining(status), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '发现'))
            .onPressed,
        isNull,
      );
    });
  }
}

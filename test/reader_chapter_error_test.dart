import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/domain/reader_settings.dart';
import 'package:read_pilot/ui/theme.dart';
import 'package:read_pilot/ui/reader/chapter_load_error.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/screens/reader_screen.dart';
import 'package:sembast/sembast_memory.dart';

void main() {
  late Database db;
  late AppController controller;
  late List<http.BaseRequest> requests;
  late Future<http.Response> Function() response;
  const origin = 'https://chapters.example';

  setUp(() async {
    requests = [];
    db = await databaseFactoryMemory.openDatabase(
      'failure-${DateTime.now().microsecondsSinceEpoch}',
    );
    final engine = SourceEngine(
      client: MockClient.streaming((request, _) async {
        requests.add(request);
        final reply = await response();
        return http.StreamedResponse(
          Stream.value(reply.bodyBytes),
          reply.statusCode,
          headers: reply.headers,
        );
      }),
    );
    controller = AppController(AppRepository(db), engine);
    await controller.initialize();
    await controller.importSources(
      jsonEncode({
        'bookSourceName': '恢复测试',
        'bookSourceUrl': origin,
        'searchUrl': '/search?q={{key}}',
        'ruleSearch': {
          'bookList': '@CSS:a',
          'name': '@text',
          'bookUrl': '@href',
        },
        'ruleToc': {
          'chapterList': '@CSS:a',
          'chapterName': '@text',
          'chapterUrl': '@href',
        },
        'ruleContent': {'content': '@CSS:article@html'},
      }),
    );
    await controller.addBook(
      Book(
        id: 'b',
        title: '书',
        author: '',
        description: '',
        category: '',
        coverStyle: 0,
        sourceLabel: '恢复测试',
        sourceId: origin,
        url: '$origin/book',
        addedAt: DateTime.utc(2026),
        chapters: [
          Chapter(
            id: 'a',
            url: '$origin/a',
            title: '第一章',
            paragraphs: ['缓存正文', '保留阅读位置'],
          ),
          Chapter(id: 'b', url: '$origin/b', title: '第二章'),
        ],
      ),
    );
    await controller.savePosition(
      'b',
      const ReadingPosition(paragraphIndex: 1),
    );
  });
  tearDown(() async {
    controller.dispose();
    await db.close();
  });
  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          controller: controller,
          bookId: 'b',
          initialPosition: const ReadingPosition(chapterIndex: 1),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(requests.map((r) => r.url.path), ['/b']);
    expect(controller.book('b')!.position.paragraphIndex, 1);
  }

  testWidgets(
    'screen 26 places the retry action below the status and explanation',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.padding = const FakeViewPadding(top: 48, bottom: 24);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme(),
          home: ChapterLoadError(
            error: const SourceException('超时', kind: SourceFailureKind.timeout),
            ink: AppColors.ink,
            muted: AppColors.muted,
            sourceLabel: '本地测试',
            chapterTitle: '第一章',
            cached: 0,
            total: 1,
            onRetry: () {},
            onChangeSource: () {},
            onReturn: () {},
          ),
        ),
      );
      final retry = tester.getRect(find.byKey(const Key('reader-error-retry')));
      // Measured from the 390-wide design: 205-wide blue surface at y=385.
      expect(retry.top, closeTo(385, 3));
      expect(retry.width, 205);
      expect(retry.height, greaterThanOrEqualTo(48));
    },
  );

  testWidgets('screen 26 recovery actions remain reachable with large text', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 480);
    addTearDown(tester.view.reset);
    var retries = 0;
    var changes = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: ChapterLoadError(
          error: const SourceException('超时', kind: SourceFailureKind.timeout),
          ink: AppColors.ink,
          muted: AppColors.muted,
          sourceLabel: '本机测试书源',
          chapterTitle: '第一章',
          cached: 0,
          total: 1,
          onRetry: () => retries++,
          onChangeSource: () => changes++,
          onReturn: () {},
        ),
      ),
    );
    for (final key in ['reader-error-retry', 'reader-error-change-source']) {
      final action = find.byKey(Key(key));
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      await tester.tap(action);
    }
    expect(retries, 1);
    expect(changes, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a cold failure has its own white page and returns to saved reading',
    (tester) async {
      response = () async => http.Response('', 503);
      await open(tester);
      expect(find.text('返回阅读'), findsOneWidget);
      expect(find.byKey(const Key('reader-tool-bottom')), findsNothing);
      expect(find.byKey(const Key('reader-settings')), findsNothing);
      expect(
        tester
            .widget<Scaffold>(find.byKey(const Key('reader-failure-page')))
            .backgroundColor,
        Colors.white,
      );
      await tester.tap(find.byKey(const Key('topbar-back')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reader-failure-page')), findsNothing);
      expect(controller.book('b')!.position.chapterIndex, 0);
      expect(controller.book('b')!.position.paragraphIndex, 1);
      expect(requests, hasLength(1));
    },
  );

  testWidgets(
    'cold failure in night mode returns to caller when saved chapter is not cached',
    (tester) async {
      response = () async => http.Response('', 503);
      await tester.runAsync(() async {
        await controller.updateSettings(
          controller.settings.copyWith(theme: ReaderTheme.dark),
        );
        await controller.savePosition(
          'b',
          const ReadingPosition(chapterIndex: 1),
        );
      });
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: nav,
          home: const Scaffold(body: Text('书架')),
        ),
      );
      unawaited(
        nav.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => ReaderScreen(controller: controller, bookId: 'b'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final page = tester.widget<Scaffold>(
        find.byKey(const Key('reader-failure-page')),
      );
      expect(page.backgroundColor, AppColors.night);
      final headline = tester.widget<Text>(find.text('这一章，暂时没有加载出来'));
      expect(headline.style!.color, AppColors.nightInk);
      await tester.tap(find.byKey(const Key('topbar-back')));
      await tester.pumpAndSettle();
      expect(find.text('书架'), findsOneWidget);
      expect(controller.book('b')!.position.chapterIndex, 1);
      expect(requests, hasLength(1));
    },
  );

  testWidgets(
    'offline socket opens a real cached chapter without fetching it',
    (tester) async {
      final errno = Platform.isWindows
          ? 10050
          : Platform.isMacOS || Platform.isIOS
          ? 50
          : 100;
      response = () async => throw SocketException(
        'network down',
        osError: OSError('down', errno),
      );
      await open(tester);
      expect(find.text('这一章还没有下载'), findsOneWidget);
      await tester.tap(find.text('阅读已下载章节'));
      await tester.pumpAndSettle();
      expect(find.text('这一章还没有下载'), findsNothing);
      expect(requests, hasLength(1));
      expect(controller.book('b')!.position.chapterIndex, 0);
    },
  );

  testWidgets(
    'HTTP 401 only offers local guidance; no auth request or automatic retry',
    (tester) async {
      response = () async => http.Response('', 401);
      await open(tester);
      await tester.tap(find.text('查看登录引导'));
      await tester.pumpAndSettle();
      expect(find.textContaining('不会读取或保存登录凭据'), findsOneWidget);
      expect(requests, hasLength(1));
      expect(controller.book('b')!.position.chapterIndex, 0);
    },
  );

  testWidgets(
    'timeout allows retrying the failed chapter after the source recovers',
    (tester) async {
      response = () async => throw TimeoutException('connection timed out');
      await open(tester);
      expect(find.textContaining('来源响应超时'), findsOneWidget);
      response = () async =>
          http.Response('<article>Readable text</article>', 200);
      await tester.tap(find.text('重新加载'));
      await tester.pumpAndSettle();
      expect(controller.book('b')!.chapters[1].paragraphs, ['Readable text']);
      expect(requests.map((r) => r.url.path), ['/b', '/b']);
    },
  );

  for (final status in [403, 503, 200]) {
    testWidgets('HTTP $status without a confirmed signal stays generic', (
      tester,
    ) async {
      response = () async => http.Response(
        '登录后阅读',
        status,
        headers: {'content-type': 'text/html; charset=utf-8'},
      );
      await open(tester);
      expect(find.text('重新加载'), findsOneWidget);
      expect(find.text('查看登录引导'), findsNothing);
      expect(find.text('阅读已下载章节'), findsNothing);
    });
  }
}

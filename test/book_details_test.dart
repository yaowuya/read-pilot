import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/domain/book_source.dart';
import 'package:read_pilot/domain/source_switch_candidate.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/components/book_cover.dart';
import 'package:read_pilot/ui/components/book_details.dart';
import 'package:read_pilot/ui/components/design.dart';
import 'package:read_pilot/ui/theme.dart';
import 'package:sembast/sembast_memory.dart';

Book _remoteBook({
  String id = 'shelf-book',
  String sourceId = 'https://old.example',
  String sourceLabel = '旧源',
  String? coverUrl,
  String author = '测试作者',
}) => Book(
  id: id,
  title: '测试书',
  author: author,
  description: '简介',
  category: '文学',
  coverStyle: 0,
  sourceLabel: sourceLabel,
  sourceId: sourceId,
  url: '$sourceId/book',
  coverUrl: coverUrl,
  chapters: [
    Chapter(
      id: '$sourceId/chapter',
      title: '第一章',
      url: '$sourceId/chapter',
      paragraphs: const ['正文'],
    ),
  ],
  addedAt: DateTime.utc(2026),
);

const _alternateSourceId = 'https://new.example';
const _otherAuthorSourceId = 'https://other-author.example';
const _unsupportedScript = '@js:java.get("fixture")';

BookSource _fallbackSource(
  String id,
  String name, {
  bool catalogFails = false,
  bool unsafeCatalog = false,
  bool chapterFails = false,
  bool fillAuthorOnDetail = false,
}) => BookSource({
  'bookSourceUrl': id,
  'bookSourceName': name,
  'enabled': true,
  'searchUrl': '/search?q={{key}}',
  'ruleSearch': {
    'bookList': '@CSS:.book',
    'name': '@CSS:a@text',
    'author': '@CSS:.author@text',
    'bookUrl': '@CSS:a@href',
  },
  if (fillAuthorOnDetail) 'ruleBookInfo': {'author': '@CSS:.author@text'},
  'ruleToc': {
    'chapterList': unsafeCatalog ? '@XPath://div[not(@class)]/a' : '@CSS:a',
    'chapterName': catalogFails ? '@text$_unsupportedScript' : '@text',
    'chapterUrl': '@href',
  },
  'ruleContent': {
    'content': chapterFails
        ? '@CSS:article@html$_unsupportedScript'
        : '@CSS:article@html',
  },
});

class _FailingShelfWrite extends AppRepository {
  _FailingShelfWrite(super.database);

  @override
  Future<void> saveBook(Book book) async {
    throw StateError('测试书架写入失败');
  }
}

class _SlowShelfWrite extends AppRepository {
  _SlowShelfWrite(super.database);

  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> saveBook(Book book) async {
    if (!started.isCompleted) started.complete();
    await release.future;
    await super.saveBook(book);
  }
}

class _DetailsController extends AppController {
  _DetailsController(super.repository, super.engine, this.current);

  Book current;
  List<Book> candidates = [];
  int failedSources = 0;
  Object? candidateError;
  Object? coverError;
  bool switched = false;
  bool refreshed = false;
  bool onShelf = true;

  SourceCandidateSearchResult _candidateResult() => SourceCandidateSearchResult(
    candidates,
    failedSources: failedSources,
    candidateInfoById: {
      for (final candidate in candidates)
        candidate.id: const SourceCandidateInfo(
          chapterCount: 1,
          mappedChapterIndex: 0,
          mappedChapterTitle: '第一章',
          wordCount: 2,
        ),
    },
  );

  @override
  Book? book(String id) => onShelf && id == current.id ? current : null;

  @override
  Future<SourceCandidateSearchResult> findSourceCandidates(
    String bookId, {
    Future<void>? abortTrigger,
  }) async {
    if (candidateError != null) throw candidateError!;
    return _candidateResult();
  }

  @override
  Future<SourceCandidateSearchResult> findSourceCandidatesFor(
    Book current, {
    Set<String>? sourceIds,
    Future<void>? abortTrigger,
    void Function(
      SourceCandidateSearchResult partial,
      int processed,
      int total,
    )?
    onUpdate,
    ValueListenable<bool>? pauseMetadata,
  }) async {
    if (candidateError != null) throw candidateError!;
    return _candidateResult();
  }

  @override
  Future<Book> switchBookSource(
    String bookId,
    Book candidate, {
    SourceCandidateSearchResult? discoveredCandidates,
  }) async {
    switched = true;
    current = current.rebindSource(candidate, position: current.position);
    notifyListeners();
    return current;
  }

  @override
  Future<Book> refreshBookCover(String bookId) async {
    refreshed = true;
    current = current.copyWith(coverUrl: '${current.sourceId}/refreshed.png');
    notifyListeners();
    return current;
  }

  @override
  Future<Uint8List?> loadBookCover(Book value) async {
    if (coverError != null) throw coverError!;
    return Uint8List.fromList(const [
      0x89,
      0x50,
      0x4e,
      0x47,
      0x0d,
      0x0a,
      0x1a,
      0x0a,
    ]);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database database;
  late _DetailsController controller;

  setUp(() async {
    database = await databaseFactoryMemory.openDatabase(
      'details-${DateTime.now().microsecondsSinceEpoch}',
    );
    controller = _DetailsController(
      AppRepository(database),
      SourceEngine(),
      _remoteBook(coverUrl: 'https://old.example/cover.png'),
    );
  });

  tearDown(() async {
    controller.dispose();
    await database.close();
  });

  Future<void> pumpDetails(
    WidgetTester tester, {
    bool useAppTheme = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: useAppTheme ? appTheme() : null,
        darkTheme: useAppTheme ? appTheme(Brightness.dark) : null,
        home: Scaffold(
          body: BookDetails(
            book: controller.current,
            controller: controller,
            onRead: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<AppController> pumpFallbackDetails(
    WidgetTester tester,
    List<Book> opened, {
    bool originalChapterFails = false,
    bool originalXPathFails = false,
    String originalAuthor = '测试作者',
    bool alternateChapterFails = false,
    bool alternateFillsAuthor = false,
    bool failShelfWrite = false,
    AppRepository? repository,
    ValueChanged<Book>? onOpenNotes,
    List<Book> searchCandidates = const [],
    Future<void> Function(Uri)? onRequest,
  }) async {
    final original = _remoteBook(
      id: 'search-result',
      author: originalAuthor,
    ).copyWith(chapters: []);
    final appRepository =
        repository ??
        (failShelfWrite
            ? _FailingShelfWrite(database)
            : AppRepository(database));
    final app = AppController(
      appRepository,
      SourceEngine(
        client: MockClient((request) async {
          await onRequest?.call(request.url);
          final otherAuthor = request.url.origin == _otherAuthorSourceId;
          final author = otherAuthor ? '另一位作家' : original.author;
          final body = switch (request.url.path) {
            '/search' =>
              '<div class="book"><a href="/book">${original.title}</a>'
                  '<span class="author">$author</span></div>',
            '/book' =>
              '<span class="author">真实作者</span>'
                  '<a href="/chapter">第一章</a>',
            '/chapter' when otherAuthor =>
              '<article>同名书的正文更长，即使按字数排序也不能选错作者。</article>',
            '/chapter' => '<article>这里是可阅读的正文。</article>',
            _ => fail('Unexpected request ${request.url}'),
          };
          return http.Response(
            body,
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
        }),
      ),
    );
    addTearDown(app.dispose);
    await tester.runAsync(() async {
      await appRepository.saveSources([
        _fallbackSource(
          original.sourceId!,
          original.sourceLabel,
          catalogFails: !originalChapterFails && !originalXPathFails,
          unsafeCatalog: originalXPathFails,
          chapterFails: originalChapterFails,
        ),
        _fallbackSource(
          _alternateSourceId,
          '新源',
          chapterFails: alternateChapterFails,
          fillAuthorOnDetail: alternateFillsAuthor,
        ),
        _fallbackSource(_otherAuthorSourceId, '异作者源'),
      ]);
      await app.initialize(deferLibraryChoice: true);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: const Scaffold(),
        initialRoute: '/details',
        routes: {
          '/details': (_) => BookDetails(
            book: original,
            controller: app,
            onRead: opened.add,
            searchCandidates: searchCandidates,
            onOpenNotes: onOpenNotes,
          ),
        },
      ),
    );
    await tester.pumpAndSettle();
    return app;
  }

  /// 设计稿把换源、刷新封面、缓存收进「更多」菜单，测试统一从菜单进。
  Future<void> pickFromMore(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(const Key('book-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  testWidgets('remote details expose source and cover actions', (tester) async {
    controller.candidates = [
      _remoteBook(
        id: 'candidate',
        sourceId: 'https://new.example',
        sourceLabel: '新源',
      ),
    ];
    await pumpDetails(tester);

    await tester.tap(find.byKey(const Key('book-more')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('book-refresh-cover')), findsOneWidget);
    expect(find.byKey(const Key('book-change-source')), findsOneWidget);
    expect(find.byKey(const Key('book-cache-chapters')), findsOneWidget);
    await tester.tap(find.byKey(const Key('book-change-source')));
    await tester.pumpAndSettle();
    expect(find.textContaining('新源'), findsOneWidget);

    await tester.tap(find.byKey(const Key('source-candidate-candidate')));
    await tester.pumpAndSettle();
    expect(controller.switched, isTrue);
    expect(find.text('新源'), findsOneWidget);

    await pickFromMore(tester, 'book-refresh-cover');
    expect(controller.refreshed, isTrue);
  });

  testWidgets(
    'source switch keeps its handle and draft on the live picker surface',
    (tester) async {
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await pumpDetails(tester, useAppTheme: true);
      await pickFromMore(tester, 'book-change-source');

      final sheet = find.byType(BottomSheet);
      final material = find
          .descendant(of: sheet, matching: find.byType(Material))
          .first;
      final filter = find.byKey(const Key('source-switch-filter'));
      expect(tester.widget<Material>(material).color, Colors.white);
      expect(tester.widget<BottomSheet>(sheet).showDragHandle, isFalse);
      expect(find.byKey(const Key('source-switch-handle')), findsOneWidget);
      await tester.enterText(filter, '临时筛选');
      for (final brightness in [Brightness.dark, Brightness.light]) {
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        await tester.pumpAndSettle();
        expect(
          tester.widget<Material>(material).color,
          brightness == Brightness.dark
              ? AppPalette.dark.surface
              : Colors.white,
        );
        expect(tester.widget<TextField>(filter).controller!.text, '临时筛选');
      }
    },
  );

  testWidgets('search results switch source before joining the shelf', (
    tester,
  ) async {
    controller.onShelf = false;
    controller.candidates = [
      _remoteBook(
        id: 'candidate',
        sourceId: 'https://new.example',
        sourceLabel: '新源',
      ),
    ];
    await pumpDetails(tester);

    // 还没上架的搜索结果也应该能换源，否则只能先加入书架再换。
    await tester.tap(find.byKey(const Key('book-more')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('book-change-source')), findsOneWidget);
    expect(find.text('加入书架'), findsOneWidget);
    await tester.tap(find.byKey(const Key('book-change-source')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('source-candidate-candidate')));
    await tester.pumpAndSettle();

    // 换源结果留在详情页上，父级持有的旧对象不会把它改回去。
    expect(find.text('新源'), findsOneWidget);
    expect(find.text('加入书架'), findsOneWidget);
  });

  for (final originalChapterFails in [false, true]) {
    final failure = originalChapterFails ? 'first chapter' : 'catalog';
    testWidgets(
      'first Read tap opens a matching alternate after the $failure fails',
      (tester) async {
        final opened = <Book>[];
        final app = await pumpFallbackDetails(
          tester,
          opened,
          originalChapterFails: originalChapterFails,
        );

        await tester.tap(find.byKey(const Key('book-read')));
        await tester.pumpAndSettle();

        expect(opened.map((book) => book.sourceId), [_alternateSourceId]);
        expect(
          opened.single.chapters.single.url,
          '$_alternateSourceId/chapter',
        );
        expect(opened.single.chapters.single.paragraphs, ['这里是可阅读的正文。']);
        expect(find.byType(BookDetails), findsNothing);
        final saved = (await tester.runAsync(app.repository.books))!;
        expect(saved.map((book) => (book.id, book.sourceId)), [
          (opened.single.id, _alternateSourceId),
        ]);
      },
    );
  }

  testWidgets(
    'first Read tap falls back when the catalog rule is outside the safe subset',
    (tester) async {
      final opened = <Book>[];
      await pumpFallbackDetails(tester, opened, originalXPathFails: true);

      await tester.tap(find.byKey(const Key('book-read')));
      await tester.pumpAndSettle();

      expect(opened.map((book) => book.sourceId), [_alternateSourceId]);
      expect(opened.single.chapters.single.paragraphs, ['这里是可阅读的正文。']);
      expect(find.byType(BookDetails), findsNothing);
    },
  );

  testWidgets(
    'a detail page may fill the placeholder author of a matching candidate',
    (tester) async {
      final opened = <Book>[];
      await pumpFallbackDetails(
        tester,
        opened,
        originalAuthor: '作者未提供',
        alternateFillsAuthor: true,
      );

      await tester.tap(find.byKey(const Key('book-read')));
      await tester.pumpAndSettle();

      expect(opened.single.sourceId, _alternateSourceId);
      expect(opened.single.author, '真实作者');
      expect(find.byType(BookDetails), findsNothing);
    },
  );

  testWidgets(
    'first Add to Shelf tap saves a matching alternate after the catalog fails',
    (tester) async {
      final opened = <Book>[];
      final app = await pumpFallbackDetails(tester, opened);

      await tester.tap(find.byKey(const Key('book-add-shelf')));
      await tester.pumpAndSettle();

      expect(find.text('已在书架'), findsOneWidget);
      expect(find.text('新源'), findsOneWidget);
      expect(opened, isEmpty);
      final saved = (await tester.runAsync(app.repository.books))!;
      expect(saved.map((book) => book.sourceId), [_alternateSourceId]);
    },
  );

  testWidgets('tries the existing search hit before making new searches', (
    tester,
  ) async {
    final requests = <Uri>[];
    final opened = <Book>[];
    await pumpFallbackDetails(
      tester,
      opened,
      searchCandidates: [
        _remoteBook(
          id: 'existing-search-hit',
          sourceId: _alternateSourceId,
        ).copyWith(chapters: []),
      ],
      onRequest: (uri) async => requests.add(uri),
    );

    await tester.tap(find.byKey(const Key('book-read')));
    await tester.pumpAndSettle();

    expect(opened.single.id, 'existing-search-hit');
    expect(requests.map((uri) => uri.path), ['/book', '/book', '/chapter']);
  });

  testWidgets(
    'stopping fallback discards a late chapter and keeps the shelf unchanged',
    (tester) async {
      final opened = <Book>[];
      final chapterRequested = Completer<void>();
      final releaseChapter = Completer<void>();
      addTearDown(() {
        if (!releaseChapter.isCompleted) releaseChapter.complete();
      });
      final app = await pumpFallbackDetails(
        tester,
        opened,
        onOpenNotes: (_) {},
        onRequest: (uri) async {
          if (uri.origin == _alternateSourceId && uri.path == '/chapter') {
            chapterRequested.complete();
            await releaseChapter.future;
          }
        },
      );
      await tester.tap(find.byKey(const Key('book-read')));
      for (var i = 0; i < 20 && !chapterRequested.isCompleted; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(chapterRequested.isCompleted, isTrue);
      // Opening another route now would hide the page and drop the result.
      expect(
        tester
            .widget<PopupMenuButton>(find.byKey(const Key('book-more')))
            .enabled,
        isFalse,
      );
      expect(
        tester.widget<ListRow>(find.byKey(const Key('book-notes-row'))).onTap,
        isNull,
      );
      await tester.tap(find.byKey(const Key('book-cancel-source-search')));
      await tester.pumpAndSettle();
      releaseChapter.complete();
      await tester.pumpAndSettle();

      expect(find.byType(BookDetails), findsOneWidget);
      expect(find.text('开始阅读'), findsOneWidget);
      expect(
        tester
            .widget<PopupMenuButton>(find.byKey(const Key('book-more')))
            .enabled,
        isTrue,
      );
      expect(
        tester.widget<ListRow>(find.byKey(const Key('book-notes-row'))).onTap,
        isNotNull,
      );
      expect(opened, isEmpty);
      expect(await tester.runAsync(app.repository.books), isEmpty);
    },
  );

  testWidgets('a route pop during the shelf write rolls back the new book', (
    tester,
  ) async {
    final opened = <Book>[];
    final slow = _SlowShelfWrite(database);
    addTearDown(() {
      if (!slow.release.isCompleted) slow.release.complete();
    });
    final app = await pumpFallbackDetails(tester, opened, repository: slow);
    await tester.tap(find.byKey(const Key('book-read')));
    for (var i = 0; i < 80 && !slow.started.isCompleted; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(slow.started.isCompleted, isTrue);
    await tester.pump();
    // The verified replacement is being saved; Stop must not promise a cancel
    // that would leave the write behind, so it is hidden.
    expect(find.byKey(const Key('book-cancel-source-search')), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    slow.release.complete();
    await tester.pumpAndSettle();

    expect(opened, isEmpty);
    expect(app.books, isEmpty);
    expect(await tester.runAsync(app.repository.books), isEmpty);
  });

  testWidgets(
    'an old search hit cannot open a shelf book rebound to another author',
    (tester) async {
      final opened = <Book>[];
      const hitId = 'rebound-search-hit';
      final app = await pumpFallbackDetails(
        tester,
        opened,
        searchCandidates: [
          _remoteBook(
            id: hitId,
            sourceId: _alternateSourceId,
          ).copyWith(chapters: []),
        ],
      );
      await tester.runAsync(
        () => app.addBook(
          _remoteBook(
            id: hitId,
            sourceId: _otherAuthorSourceId,
          ).copyWith(author: '另一位作家'),
        ),
      );

      await tester.tap(find.byKey(const Key('book-read')));
      await tester.pumpAndSettle();

      expect(opened, isEmpty);
      expect(find.text('手动换源'), findsOneWidget);
      expect(app.books.single.author, '另一位作家');
    },
  );

  testWidgets('an alternate is not shown as shelved if saving it fails', (
    tester,
  ) async {
    final opened = <Book>[];
    final app = await pumpFallbackDetails(tester, opened, failShelfWrite: true);

    await tester.tap(find.byKey(const Key('book-add-shelf')));
    await tester.pumpAndSettle();

    expect(find.textContaining('测试书架写入失败'), findsOneWidget);
    expect(find.text('已在书架'), findsNothing);
    expect(opened, isEmpty);
    expect(app.books, isEmpty);
    expect(await tester.runAsync(app.repository.books), isEmpty);
  });

  testWidgets(
    'a readable book by another author cannot replace an unreadable match',
    (tester) async {
      final opened = <Book>[];
      final app = await pumpFallbackDetails(
        tester,
        opened,
        alternateChapterFails: true,
      );

      await tester.tap(find.byKey(const Key('book-add-shelf')));
      await tester.pumpAndSettle();

      expect(find.text('加入书架'), findsOneWidget);
      expect(find.text('异作者源'), findsNothing);
      expect(find.text('没有找到可用书源。'), findsOneWidget);
      expect(find.text('手动换源'), findsOneWidget);
      expect(opened, isEmpty);
      expect(await tester.runAsync(app.repository.books), isEmpty);
    },
  );

  testWidgets('local books hide source actions', (tester) async {
    controller.current = Book(
      id: 'local',
      title: '本地书',
      author: '作者',
      description: '',
      category: '本地',
      coverStyle: 0,
      sourceLabel: '本地导入',
      chapters: [
        Chapter(id: 'c', title: '正文', paragraphs: const ['内容']),
      ],
      addedAt: DateTime.utc(2026),
    );
    await pumpDetails(tester);

    // 本地书仍有正文替换与缓存操作，但没有换源与刷新封面。
    await tester.tap(find.byKey(const Key('book-more')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('book-refresh-cover')), findsNothing);
    expect(find.byKey(const Key('book-change-source')), findsNothing);
    expect(find.byKey(const Key('book-text-rules')), findsOneWidget);
  });

  testWidgets('source sheet distinguishes empty and failed searches', (
    tester,
  ) async {
    await pumpDetails(tester);
    await pickFromMore(tester, 'book-change-source');
    expect(find.byKey(const Key('source-switch-empty')), findsOneWidget);
    Navigator.of(tester.element(find.byType(BookDetails))).pop();
    await tester.pumpAndSettle();

    controller.candidateError = StateError('候选搜索失败');
    await pickFromMore(tester, 'book-change-source');
    expect(find.byKey(const Key('source-switch-error')), findsOneWidget);
    expect(find.textContaining('候选搜索失败'), findsOneWidget);
  });

  testWidgets('refresh reloads cover bytes even when its URL is unchanged', (
    tester,
  ) async {
    var calls = 0;
    Future<Uint8List?> loader(Book book) async {
      calls++;
      return null;
    }

    Widget cover(Book book) => MaterialApp(
      home: BookCover(book: book, imageLoader: loader),
    );
    final original = controller.current;
    await tester.pumpWidget(cover(original));
    await tester.pumpAndSettle();
    expect(calls, 1);
    await tester.pumpWidget(
      cover(original.copyWith(coverUrl: original.coverUrl)),
    );
    await tester.pumpAndSettle();
    expect(calls, 2);
  });

  testWidgets('cover loader failure keeps generated cover visible', (
    tester,
  ) async {
    controller.coverError = StateError('封面失败');
    await tester.pumpWidget(
      MaterialApp(
        home: BookCover(
          book: controller.current,
          imageLoader: controller.loadBookCover,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('book-cover-generated')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
